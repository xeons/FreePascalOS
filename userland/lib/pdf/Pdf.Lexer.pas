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
  The PDF lexer (ISO 32000-1, 7.2): the tokens of a file or a content
  stream over bytes in memory.

  White space is NUL, tab, line feed, form feed, carriage return and
  space; % starts a comment to the end of the line. Tokens: numbers
  (integers and reals, with the sloppy forms real files have: "--5",
  "5.", ".5", "1.2.3" read as far as it makes sense), literal strings
  with balanced parentheses and escapes, hexadecimal strings (an odd
  last digit followed by 0), names with #xx escapes, the delimiters
  [ ] << >> and braces, and keywords (any other run of regular characters:
  obj, R, true, content operators).

  Nothing here can read past the end: a string or name that runs off
  the end just ends there. Strings longer than MaximumStringLength are
  cut (the rest is skipped), so a broken file cannot make one huge.
}
unit Pdf.Lexer;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils;

const
  MaximumStringLength = 64 * 1024 * 1024;

type
  TPdfTokenKind = (TokenEnd, TokenInteger, TokenReal, TokenString, TokenHexString, TokenName, TokenKeyword,
    TokenArrayOpen, TokenArrayClose, TokenDictionaryOpen, TokenDictionaryClose, TokenBraceOpen, TokenBraceClose);

  TPdfToken = record
    Kind: TPdfTokenKind;
    { Strings' bytes, names (no slash), keywords. }
    Text: RawByteString;
    Number: Double;
    IntegerValue: Int64;
    { Where the token started. }
    Position: SizeInt;
  end;

  TPdfLexer = record
    Data: PByte;
    Length: SizeInt;
    Position: SizeInt;
  end;

procedure StartLexer(out Lexer: TPdfLexer; Data: PByte; Length: SizeInt; Position: SizeInt = 0);
function NextToken(var Lexer: TPdfLexer; out Token: TPdfToken): Boolean;
procedure SkipWhiteSpace(var Lexer: TPdfLexer);

function IsWhiteSpace(Value: Byte): Boolean; inline;
function IsDelimiter(Value: Byte): Boolean; inline;
function IsRegularCharacter(Value: Byte): Boolean; inline;
{ The keyword at Position (a run of regular characters), '' if none. }
function KeywordAt(Data: PByte; Length, Position: SizeInt): RawByteString;

implementation

function IsWhiteSpace(Value: Byte): Boolean;
begin
  Result := Value in [0, 9, 10, 12, 13, 32];
end;

function IsDelimiter(Value: Byte): Boolean;
begin
  Result := Value in [Ord('('), Ord(')'), Ord('<'), Ord('>'), Ord('['), Ord(']'), Ord('{'), Ord('}'), Ord('/'),
    Ord('%')];
end;

function IsRegularCharacter(Value: Byte): Boolean;
begin
  Result := not IsWhiteSpace(Value) and not IsDelimiter(Value);
end;

function HexValue(Value: Byte): LongInt; inline;
begin
  case Value of
    Ord('0')..Ord('9'): Result := Value - Ord('0');
    Ord('a')..Ord('f'): Result := Value - Ord('a') + 10;
    Ord('A')..Ord('F'): Result := Value - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function KeywordAt(Data: PByte; Length, Position: SizeInt): RawByteString;
var
  Finish: SizeInt;
begin
  Finish := Position;
  while (Finish < Length) and IsRegularCharacter(Data[Finish]) and (Finish - Position < 64) do
    Inc(Finish);
  SetString(Result, PAnsiChar(Data + Position), Finish - Position);
end;

procedure StartLexer(out Lexer: TPdfLexer; Data: PByte; Length: SizeInt; Position: SizeInt);
begin
  Lexer.Data := Data;
  Lexer.Length := Length;
  Lexer.Position := Position;
  if Lexer.Position < 0 then
    Lexer.Position := 0;
end;

procedure SkipWhiteSpace(var Lexer: TPdfLexer);
begin
  while Lexer.Position < Lexer.Length do
  begin
    if IsWhiteSpace(Lexer.Data[Lexer.Position]) then
      Inc(Lexer.Position)
    else if Lexer.Data[Lexer.Position] = Ord('%') then
    begin
      while (Lexer.Position < Lexer.Length) and not (Lexer.Data[Lexer.Position] in [10, 13]) do
        Inc(Lexer.Position);
    end
    else
      Break;
  end;
end;

procedure AppendByte(var Text: RawByteString; var Used: SizeInt; Value: Byte);
begin
  if Used >= MaximumStringLength then
    Exit;
  if Used >= System.Length(Text) then
    if System.Length(Text) < 16 then
      SetLength(Text, 16)
    else
      SetLength(Text, System.Length(Text) * 2);
  Inc(Used);
  Text[Used] := AnsiChar(Value);
end;

procedure ReadLiteralString(var Lexer: TPdfLexer; var Token: TPdfToken);
var
  Depth, Digits: LongInt;
  Used: SizeInt;
  Value, Code: Byte;
begin
  Token.Kind := TokenString;
  Token.Text := '';
  Used := 0;
  Depth := 1;
  Inc(Lexer.Position);
  while Lexer.Position < Lexer.Length do
  begin
    Value := Lexer.Data[Lexer.Position];
    Inc(Lexer.Position);
    case Value of
      Ord('('):
        begin
          Inc(Depth);
          AppendByte(Token.Text, Used, Value);
        end;
      Ord(')'):
        begin
          Dec(Depth);
          if Depth = 0 then
            Break;
          AppendByte(Token.Text, Used, Value);
        end;
      Ord('\'):
        begin
          if Lexer.Position >= Lexer.Length then
            Break;
          Value := Lexer.Data[Lexer.Position];
          Inc(Lexer.Position);
          case Value of
            Ord('n'): AppendByte(Token.Text, Used, 10);
            Ord('r'): AppendByte(Token.Text, Used, 13);
            Ord('t'): AppendByte(Token.Text, Used, 9);
            Ord('b'): AppendByte(Token.Text, Used, 8);
            Ord('f'): AppendByte(Token.Text, Used, 12);
            13:
              { A backslash ends the line: the line break is not part of it. }
              if (Lexer.Position < Lexer.Length) and (Lexer.Data[Lexer.Position] = 10) then
                Inc(Lexer.Position);
            10: ;
            Ord('0')..Ord('7'):
              begin
                Code := Value - Ord('0');
                Digits := 1;
                while (Digits < 3) and (Lexer.Position < Lexer.Length) and
                  (Lexer.Data[Lexer.Position] in [Ord('0')..Ord('7')]) do
                begin
                  Code := Byte(Code * 8 + Lexer.Data[Lexer.Position] - Ord('0'));
                  Inc(Lexer.Position);
                  Inc(Digits);
                end;
                AppendByte(Token.Text, Used, Code);
              end;
          else
            AppendByte(Token.Text, Used, Value);
          end;
        end;
      13:
        begin
          { An end of line in a string is a line feed, whichever it was. }
          if (Lexer.Position < Lexer.Length) and (Lexer.Data[Lexer.Position] = 10) then
            Inc(Lexer.Position);
          AppendByte(Token.Text, Used, 10);
        end;
    else
      AppendByte(Token.Text, Used, Value);
    end;
  end;
  SetLength(Token.Text, Used);
end;

procedure ReadHexString(var Lexer: TPdfLexer; var Token: TPdfToken);
var
  Used: SizeInt;
  Digit, Pending: LongInt;
  Value: Byte;
begin
  Token.Kind := TokenHexString;
  Token.Text := '';
  Used := 0;
  Pending := -1;
  Inc(Lexer.Position);
  while Lexer.Position < Lexer.Length do
  begin
    Value := Lexer.Data[Lexer.Position];
    Inc(Lexer.Position);
    if Value = Ord('>') then
      Break;
    Digit := HexValue(Value);
    if Digit < 0 then
      Continue;
    if Pending < 0 then
      Pending := Digit
    else
    begin
      AppendByte(Token.Text, Used, Byte(Pending * 16 + Digit));
      Pending := -1;
    end;
  end;
  if Pending >= 0 then
    AppendByte(Token.Text, Used, Byte(Pending * 16));
  SetLength(Token.Text, Used);
end;

procedure ReadName(var Lexer: TPdfLexer; var Token: TPdfToken);
var
  Used: SizeInt;
  Value: Byte;
  High, Low: LongInt;
begin
  Token.Kind := TokenName;
  Token.Text := '';
  Used := 0;
  Inc(Lexer.Position);
  while Lexer.Position < Lexer.Length do
  begin
    Value := Lexer.Data[Lexer.Position];
    if not IsRegularCharacter(Value) then
      Break;
    Inc(Lexer.Position);
    if (Value = Ord('#')) and (Lexer.Position + 1 < Lexer.Length) then
    begin
      High := HexValue(Lexer.Data[Lexer.Position]);
      Low := HexValue(Lexer.Data[Lexer.Position + 1]);
      if (High >= 0) and (Low >= 0) then
      begin
        Value := Byte(High * 16 + Low);
        Inc(Lexer.Position, 2);
      end;
    end;
    if Used < 65536 then
      AppendByte(Token.Text, Used, Value);
  end;
  SetLength(Token.Text, Used);
end;

{ A number as real files write them; False if the characters are no
  number at all (then they are a keyword). }
function ReadNumber(var Lexer: TPdfLexer; var Token: TPdfToken): Boolean;
var
  Start: SizeInt;
  Negative, SeenDigit, SeenPoint: Boolean;
  IntegerPart: Double;
  Fraction, Scale: Double;
  Value: Byte;
begin
  Start := Lexer.Position;
  Negative := False;
  SeenDigit := False;
  SeenPoint := False;
  IntegerPart := 0;
  Fraction := 0;
  Scale := 1;
  while (Lexer.Position < Lexer.Length) and (Lexer.Data[Lexer.Position] in [Ord('+'), Ord('-')]) do
  begin
    if Lexer.Data[Lexer.Position] = Ord('-') then
      Negative := not Negative;
    Inc(Lexer.Position);
  end;
  while Lexer.Position < Lexer.Length do
  begin
    Value := Lexer.Data[Lexer.Position];
    if Value in [Ord('0')..Ord('9')] then
    begin
      SeenDigit := True;
      if SeenPoint then
      begin
        if Scale < 1e18 then
        begin
          Scale := Scale * 10;
          Fraction := Fraction + (Value - Ord('0')) / Scale;
        end;
      end
      else if IntegerPart < 1e300 then
        IntegerPart := IntegerPart * 10 + (Value - Ord('0'));
    end
    else if (Value = Ord('.')) and not SeenPoint then
      SeenPoint := True
    else
      Break;
    Inc(Lexer.Position);
  end;
  if not SeenDigit then
  begin
    { "-" or "." alone; treat "-" as zero, as readers do. }
    if (Lexer.Position = Start) or ((Lexer.Position < Lexer.Length) and
      IsRegularCharacter(Lexer.Data[Lexer.Position])) then
    begin
      Lexer.Position := Start;
      Exit(False);
    end;
  end;
  { Junk glued to the number ("1.2.3", "5-3") is skipped. }
  while (Lexer.Position < Lexer.Length) and (Lexer.Data[Lexer.Position] in [Ord('0')..Ord('9'), Ord('.'), Ord('-'),
    Ord('+')]) do
    Inc(Lexer.Position);
  Token.Number := IntegerPart + Fraction;
  if Negative then
    Token.Number := -Token.Number;
  if SeenPoint or (Abs(Token.Number) > 9.0e18) then
  begin
    Token.Kind := TokenReal;
    Token.IntegerValue := 0;
    if Abs(Token.Number) <= 9.0e18 then
      Token.IntegerValue := Trunc(Token.Number);
  end
  else
  begin
    Token.Kind := TokenInteger;
    Token.IntegerValue := Trunc(Token.Number);
  end;
  Result := True;
end;

function NextToken(var Lexer: TPdfLexer; out Token: TPdfToken): Boolean;
var
  Value: Byte;
  Start: SizeInt;
begin
  Token.Text := '';
  Token.Number := 0;
  Token.IntegerValue := 0;
  SkipWhiteSpace(Lexer);
  Token.Position := Lexer.Position;
  if Lexer.Position >= Lexer.Length then
  begin
    Token.Kind := TokenEnd;
    Exit(False);
  end;
  Value := Lexer.Data[Lexer.Position];
  case Value of
    Ord('('): ReadLiteralString(Lexer, Token);
    Ord('<'):
      if (Lexer.Position + 1 < Lexer.Length) and (Lexer.Data[Lexer.Position + 1] = Ord('<')) then
      begin
        Token.Kind := TokenDictionaryOpen;
        Inc(Lexer.Position, 2);
      end
      else
        ReadHexString(Lexer, Token);
    Ord('>'):
      begin
        Token.Kind := TokenDictionaryClose;
        Inc(Lexer.Position);
        if (Lexer.Position < Lexer.Length) and (Lexer.Data[Lexer.Position] = Ord('>')) then
          Inc(Lexer.Position);
      end;
    Ord('['):
      begin
        Token.Kind := TokenArrayOpen;
        Inc(Lexer.Position);
      end;
    Ord(']'):
      begin
        Token.Kind := TokenArrayClose;
        Inc(Lexer.Position);
      end;
    Ord('{'):
      begin
        Token.Kind := TokenBraceOpen;
        Inc(Lexer.Position);
      end;
    Ord('}'):
      begin
        Token.Kind := TokenBraceClose;
        Inc(Lexer.Position);
      end;
    Ord(')'):
      begin
        { A stray parenthesis: skipped as an empty keyword. }
        Token.Kind := TokenKeyword;
        Token.Text := ')';
        Inc(Lexer.Position);
      end;
    Ord('/'): ReadName(Lexer, Token);
  else
    if not ((Value in [Ord('0')..Ord('9'), Ord('+'), Ord('-'), Ord('.')]) and ReadNumber(Lexer, Token)) then
    begin
      Token.Kind := TokenKeyword;
      Start := Lexer.Position;
      while (Lexer.Position < Lexer.Length) and IsRegularCharacter(Lexer.Data[Lexer.Position]) do
        Inc(Lexer.Position);
      if Lexer.Position = Start then
        Inc(Lexer.Position);
      if Lexer.Position - Start <= 256 then
        SetString(Token.Text, PAnsiChar(Lexer.Data + Start), Lexer.Position - Start)
      else
        SetString(Token.Text, PAnsiChar(Lexer.Data + Start), 256);
    end;
  end;
  Result := True;
end;

end.
