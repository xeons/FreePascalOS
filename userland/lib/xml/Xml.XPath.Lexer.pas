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
  The XPath 1.0 lexer: an expression into tokens, with the
  disambiguation rules of section 3.7. After a token that is not one of
  @ :: ( [ , or an operator, "*" is multiplication and a name is an
  operator name (and, or, mod, div); a name followed by "(" is a node
  type or a function name, and one followed by "::" an axis name.
}
unit Xml.XPath.Lexer;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.Characters,
  Xml.XPath.Context;

type
  TXPathTokenKind = (xtEnd, xtLeftParen, xtRightParen, xtLeftBracket, xtRightBracket, xtDot, xtDotDot, xtAt,
    xtComma, xtColonColon, xtNameTest, xtNodeType, xtOperator, xtFunctionName, xtAxisName, xtLiteral, xtNumber,
    xtVariable);

  TXPathToken = record
    Kind: TXPathTokenKind;
    { An operator, a name, a literal's text, a variable's name. }
    Text: string;
    { A name test's parts ('*' as the local name for any). }
    Prefix, LocalName: string;
    Number: Double;
    { Where it starts in the expression (from 1). }
    Position: Integer;
  end;
  TXPathTokens = array of TXPathToken;

{ The tokens of Expression, ending with an xtEnd token. }
function TokenizeXPath(const Expression: string): TXPathTokens;

implementation

var
  PointFormat: TFormatSettings;

procedure Fail(const Expression: string; Position: Integer; const Reason: string);
begin
  raise EXPathError.CreateXPath(Reason + ' at ' + IntToStr(Position) + ' in "' + Expression + '"');
end;

function TokenizeXPath(const Expression: string): TXPathTokens;
var
  Count, Index, Start, Look: Integer;
  Quote: Char;
  Name, Prefix: string;
  Tokens: TXPathTokens;

  { Whether the token before is one after which "*" and names are
    operators. }
  function AfterOperand: Boolean;
  begin
    if Count = 0 then
      Exit(False);
    Result := not (Tokens[Count - 1].Kind in [xtAt, xtColonColon, xtLeftParen, xtLeftBracket, xtComma, xtOperator]);
  end;

  procedure Push(Kind: TXPathTokenKind; const Text: string; At: Integer);
  begin
    if Count = Length(Tokens) then
      SetLength(Tokens, Count * 2 + 16);
    Tokens[Count].Kind := Kind;
    Tokens[Count].Text := Text;
    Tokens[Count].Prefix := '';
    Tokens[Count].LocalName := '';
    Tokens[Count].Number := 0;
    Tokens[Count].Position := At;
    Inc(Count);
  end;

  function ReadNCName: string;
  var
    From: Integer;
    CodePoint: LongWord;
    First: Boolean;
    Next: Integer;
  begin
    From := Index;
    First := True;
    while Index <= Length(Expression) do
    begin
      Next := Index;
      CodePoint := DecodeUtf8(Expression, Next);
      if (CodePoint = Ord(':')) or (First and not IsNameStartCodePoint(CodePoint)) or
        (not First and not IsNameCodePoint(CodePoint)) then
        Break;
      Index := Next;
      First := False;
    end;
    Result := Copy(Expression, From, Index - From);
  end;

  function NextNonSpace(From: Integer): Integer;
  begin
    Result := From;
    while (Result <= Length(Expression)) and IsXmlWhitespace(Expression[Result]) do
      Inc(Result);
  end;

begin
  Tokens := nil;
  Count := 0;
  Index := 1;
  while True do
  begin
    while (Index <= Length(Expression)) and IsXmlWhitespace(Expression[Index]) do
      Inc(Index);
    if Index > Length(Expression) then
      Break;
    Start := Index;
    case Expression[Index] of
      '(': begin Push(xtLeftParen, '(', Start); Inc(Index); end;
      ')': begin Push(xtRightParen, ')', Start); Inc(Index); end;
      '[': begin Push(xtLeftBracket, '[', Start); Inc(Index); end;
      ']': begin Push(xtRightBracket, ']', Start); Inc(Index); end;
      ',': begin Push(xtComma, ',', Start); Inc(Index); end;
      '@': begin Push(xtAt, '@', Start); Inc(Index); end;
      '|', '+', '=', '-':
        begin
          Push(xtOperator, Expression[Index], Start);
          Inc(Index);
        end;
      '!':
        begin
          if (Index + 1 > Length(Expression)) or (Expression[Index + 1] <> '=') then
            Fail(Expression, Start, '"!" must be followed by "="');
          Push(xtOperator, '!=', Start);
          Inc(Index, 2);
        end;
      '<', '>':
        if (Index + 1 <= Length(Expression)) and (Expression[Index + 1] = '=') then
        begin
          Push(xtOperator, Expression[Index] + '=', Start);
          Inc(Index, 2);
        end
        else
        begin
          Push(xtOperator, Expression[Index], Start);
          Inc(Index);
        end;
      '/':
        if (Index + 1 <= Length(Expression)) and (Expression[Index + 1] = '/') then
        begin
          Push(xtOperator, '//', Start);
          Inc(Index, 2);
        end
        else
        begin
          Push(xtOperator, '/', Start);
          Inc(Index);
        end;
      ':':
        begin
          if (Index + 1 > Length(Expression)) or (Expression[Index + 1] <> ':') then
            Fail(Expression, Start, 'unexpected ":"');
          Push(xtColonColon, '::', Start);
          Inc(Index, 2);
        end;
      '*':
        begin
          if AfterOperand then
            Push(xtOperator, '*', Start)
          else
          begin
            Push(xtNameTest, '*', Start);
            Tokens[Count - 1].LocalName := '*';
          end;
          Inc(Index);
        end;
      '"', '''':
        begin
          Quote := Expression[Index];
          Look := Index + 1;
          while (Look <= Length(Expression)) and (Expression[Look] <> Quote) do
            Inc(Look);
          if Look > Length(Expression) then
            Fail(Expression, Start, 'the literal does not end');
          Push(xtLiteral, Copy(Expression, Index + 1, Look - Index - 1), Start);
          Index := Look + 1;
        end;
      '.', '0'..'9':
        if (Expression[Index] = '.') and (Index + 1 <= Length(Expression)) and (Expression[Index + 1] = '.') then
        begin
          Push(xtDotDot, '..', Start);
          Inc(Index, 2);
        end
        else if (Expression[Index] = '.') and not ((Index + 1 <= Length(Expression)) and
          (Expression[Index + 1] in ['0'..'9'])) then
        begin
          Push(xtDot, '.', Start);
          Inc(Index);
        end
        else
        begin
          while (Index <= Length(Expression)) and (Expression[Index] in ['0'..'9']) do
            Inc(Index);
          if (Index <= Length(Expression)) and (Expression[Index] = '.') then
          begin
            Inc(Index);
            while (Index <= Length(Expression)) and (Expression[Index] in ['0'..'9']) do
              Inc(Index);
          end;
          Push(xtNumber, Copy(Expression, Start, Index - Start), Start);
          Tokens[Count - 1].Number := StrToFloat(Tokens[Count - 1].Text, PointFormat);
        end;
      '$':
        begin
          Inc(Index);
          Name := ReadNCName;
          if Name = '' then
            Fail(Expression, Start, 'a variable name expected after "$"');
          if (Index + 1 <= Length(Expression)) and (Expression[Index] = ':') and (Expression[Index + 1] <> ':') then
          begin
            Inc(Index);
            Prefix := Name;
            Name := ReadNCName;
            if Name = '' then
              Fail(Expression, Start, 'a variable name expected');
            Name := Prefix + ':' + Name;
          end;
          Push(xtVariable, Name, Start);
        end;
    else
      begin
        Name := ReadNCName;
        if Name = '' then
          Fail(Expression, Start, 'unexpected "' + Expression[Index] + '"');
        if AfterOperand then
        begin
          if (Name <> 'and') and (Name <> 'or') and (Name <> 'mod') and (Name <> 'div') then
            Fail(Expression, Start, 'an operator expected, not "' + Name + '"');
          Push(xtOperator, Name, Start);
          Continue;
        end;
        Prefix := '';
        { prefix:* or prefix:local (not "::"). }
        if (Index + 1 <= Length(Expression)) and (Expression[Index] = ':') and (Expression[Index + 1] <> ':') then
        begin
          if Expression[Index + 1] = '*' then
          begin
            Push(xtNameTest, Name + ':*', Start);
            Tokens[Count - 1].Prefix := Name;
            Tokens[Count - 1].LocalName := '*';
            Inc(Index, 2);
            Continue;
          end;
          Inc(Index);
          Prefix := Name;
          Name := ReadNCName;
          if Name = '' then
            Fail(Expression, Start, 'a local name expected after "' + Prefix + ':"');
        end;
        Look := NextNonSpace(Index);
        if (Look <= Length(Expression)) and (Expression[Look] = '(') then
        begin
          if (Prefix = '') and ((Name = 'comment') or (Name = 'text') or (Name = 'node') or
            (Name = 'processing-instruction')) then
            Push(xtNodeType, Name, Start)
          else if Prefix <> '' then
            Push(xtFunctionName, Prefix + ':' + Name, Start)
          else
            Push(xtFunctionName, Name, Start);
        end
        else if (Look + 1 <= Length(Expression)) and (Expression[Look] = ':') and (Expression[Look + 1] = ':') then
        begin
          if Prefix <> '' then
            Fail(Expression, Start, 'an axis name has no prefix');
          Push(xtAxisName, Name, Start);
        end
        else
        begin
          if Prefix <> '' then
            Push(xtNameTest, Prefix + ':' + Name, Start)
          else
            Push(xtNameTest, Name, Start);
          Tokens[Count - 1].Prefix := Prefix;
          Tokens[Count - 1].LocalName := Name;
        end;
      end;
    end;
  end;
  Push(xtEnd, '', Length(Expression) + 1);
  SetLength(Tokens, Count);
  Result := Tokens;
end;

initialization
  PointFormat := DefaultFormatSettings;
  PointFormat.DecimalSeparator := '.';
  PointFormat.ThousandSeparator := #0;
end.
