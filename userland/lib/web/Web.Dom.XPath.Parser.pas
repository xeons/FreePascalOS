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
  XPath 1.0's grammar (sections 2 and 3, the lexical rules of 3.7): the
  text is cut into tokens, then parsed by recursive descent into the
  expression tree of Web.Dom.XPath.Steps, .Operators and .Functions.
  Where a name or "*" is an operator ("div", "mod", "and", "or", the
  multiplication) follows from the place it is read in, which is what
  the lexical rules come to. Variables are refused (there is no way to
  bind them).
}
unit Web.Dom.XPath.Parser;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom.XPath.Values;

{ The tree of Text (raises EXPathError). }
function ParseXPath(const Text: string): TXPathExpr;

implementation

uses
  SysUtils,
  Web.Dom.XPath.Steps,
  Web.Dom.XPath.Operators,
  Web.Dom.XPath.Functions;

type
  TTokenKind = (TokenEnd, TokenSymbol, TokenNumber, TokenLiteral, TokenName, TokenStar, TokenVariable);

  TToken = record
    Kind: TTokenKind;
    Text: string;
    Number: Double;
  end;

  TXPathParser = class
  private
    FTokens: array of TToken;
    FIndex: Integer;
    procedure Tokenize(const Text: string);
    function Peek(Ahead: Integer = 0): TToken;
    function IsSymbol(const Symbol: string; Ahead: Integer = 0): Boolean;
    function IsName(const Name: string): Boolean;
    procedure Expect(const Symbol: string);
    procedure Fail(const Message: string);
    function ParseOr: TXPathExpr;
    function ParseAnd: TXPathExpr;
    function ParseEquality: TXPathExpr;
    function ParseRelational: TXPathExpr;
    function ParseAdditive: TXPathExpr;
    function ParseMultiplicative: TXPathExpr;
    function ParseUnary: TXPathExpr;
    function ParseUnion: TXPathExpr;
    function ParsePath: TXPathExpr;
    function ParsePrimary: TXPathExpr;
    function ParseFunctionCall: TXPathExpr;
    procedure ParsePredicates(var Predicates: TXPathPredicates);
    procedure ParseRelativePath(Path: TXPathPathExpr);
    function ParseStep: TXPathStep;
    function StartsFilter: Boolean;
  public
    function Parse(const Text: string): TXPathExpr;
  end;

const
  NodeTypeNames: array[0..3] of string = ('comment', 'text', 'processing-instruction', 'node');

function IsNameStart(Ch: Char): Boolean; inline;
begin
  Result := (Ch in ['A'..'Z', 'a'..'z', '_']) or (Ord(Ch) >= 128);
end;

function IsNameChar(Ch: Char): Boolean; inline;
begin
  Result := IsNameStart(Ch) or (Ch in ['0'..'9', '.', '-']);
end;

function IsNodeTypeName(const Name: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(NodeTypeNames) do
    if NodeTypeNames[Index] = Name then
      Exit(True);
  Result := False;
end;

procedure TXPathParser.Fail(const Message: string);
begin
  raise EXPathError.Create('XPath: ' + Message);
end;

procedure TXPathParser.Tokenize(const Text: string);
var
  Position, Start, Count: Integer;
  Token: TToken;
  Settings: TFormatSettings;
  Quote: Char;
begin
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  Count := 0;
  Position := 1;
  while True do
  begin
    while (Position <= Length(Text)) and (Text[Position] in [' ', #9, #10, #13]) do
      Inc(Position);
    Token := Default(TToken);
    if Position > Length(Text) then
    begin
      Token.Kind := TokenEnd;
      Insert(Token, FTokens, Count);
      Exit;
    end;
    Start := Position;
    case Text[Position] of
      '''', '"':
        begin
          Quote := Text[Position];
          Inc(Position);
          while (Position <= Length(Text)) and (Text[Position] <> Quote) do
            Inc(Position);
          if Position > Length(Text) then
            Fail('a literal without its closing quote');
          Token.Kind := TokenLiteral;
          Token.Text := Copy(Text, Start + 1, Position - Start - 1);
          Inc(Position);
        end;
      '0'..'9':
        begin
          while (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) do
            Inc(Position);
          if (Position <= Length(Text)) and (Text[Position] = '.') then
          begin
            Inc(Position);
            while (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) do
              Inc(Position);
          end;
          Token.Kind := TokenNumber;
          Token.Number := StrToFloat(Copy(Text, Start, Position - Start), Settings);
        end;
      '.':
        if (Position < Length(Text)) and (Text[Position + 1] in ['0'..'9']) then
        begin
          Inc(Position);
          while (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) do
            Inc(Position);
          Token.Kind := TokenNumber;
          Token.Number := StrToFloat('0' + Copy(Text, Start, Position - Start), Settings);
        end
        else
        begin
          Token.Kind := TokenSymbol;
          if (Position < Length(Text)) and (Text[Position + 1] = '.') then
            Token.Text := '..'
          else
            Token.Text := '.';
          Inc(Position, Length(Token.Text));
        end;
      '*':
        begin
          Token.Kind := TokenStar;
          Token.Text := '*';
          Inc(Position);
        end;
      '$':
        begin
          Inc(Position);
          while (Position <= Length(Text)) and (IsNameChar(Text[Position]) or (Text[Position] = ':')) do
            Inc(Position);
          Token.Kind := TokenVariable;
          Token.Text := Copy(Text, Start + 1, Position - Start - 1);
        end;
      '/', ':', '!', '<', '>':
        begin
          Token.Kind := TokenSymbol;
          if (Position < Length(Text)) and
             (((Text[Position] = '/') and (Text[Position + 1] = '/')) or
              ((Text[Position] = ':') and (Text[Position + 1] = ':')) or
              ((Text[Position] in ['!', '<', '>']) and (Text[Position + 1] = '='))) then
            Token.Text := Copy(Text, Position, 2)
          else
            Token.Text := Text[Position];
          if (Token.Text = '!') or (Token.Text = ':') then
            Fail('"' + Token.Text + '" alone');
          Inc(Position, Length(Token.Text));
        end;
      '(', ')', '[', ']', '@', ',', '|', '+', '-', '=':
        begin
          Token.Kind := TokenSymbol;
          Token.Text := Text[Position];
          Inc(Position);
        end;
    else
      if not IsNameStart(Text[Position]) then
        Fail('"' + Text[Position] + '" where it cannot be');
      while (Position <= Length(Text)) and IsNameChar(Text[Position]) do
        Inc(Position);
      { A QName ("prefix:name") or "prefix:*", not an axis's "::". }
      if (Position < Length(Text)) and (Text[Position] = ':') and (Text[Position + 1] <> ':') then
      begin
        Inc(Position);
        if (Position <= Length(Text)) and (Text[Position] = '*') then
          Inc(Position)
        else
          while (Position <= Length(Text)) and IsNameChar(Text[Position]) do
            Inc(Position);
      end;
      Token.Kind := TokenName;
      Token.Text := Copy(Text, Start, Position - Start);
    end;
    Insert(Token, FTokens, Count);
    Inc(Count);
  end;
end;

function TXPathParser.Peek(Ahead: Integer): TToken;
begin
  if FIndex + Ahead > High(FTokens) then
    Result := FTokens[High(FTokens)]
  else
    Result := FTokens[FIndex + Ahead];
end;

function TXPathParser.IsSymbol(const Symbol: string; Ahead: Integer): Boolean;
begin
  Result := (Peek(Ahead).Kind = TokenSymbol) and (Peek(Ahead).Text = Symbol);
end;

function TXPathParser.IsName(const Name: string): Boolean;
begin
  Result := (Peek.Kind = TokenName) and (Peek.Text = Name);
end;

procedure TXPathParser.Expect(const Symbol: string);
begin
  if not IsSymbol(Symbol) then
    Fail('"' + Symbol + '" expected');
  Inc(FIndex);
end;

function TXPathParser.Parse(const Text: string): TXPathExpr;
begin
  Tokenize(Text);
  FIndex := 0;
  Result := ParseOr;
  if Peek.Kind <> TokenEnd then
  begin
    Result.Free;
    Fail('something after the expression');
  end;
end;

function TXPathParser.ParseOr: TXPathExpr;
begin
  Result := ParseAnd;
  while IsName('or') do
  begin
    Inc(FIndex);
    Result := TXPathBinaryExpr.Create(OperatorOr, Result, ParseAnd);
  end;
end;

function TXPathParser.ParseAnd: TXPathExpr;
begin
  Result := ParseEquality;
  while IsName('and') do
  begin
    Inc(FIndex);
    Result := TXPathBinaryExpr.Create(OperatorAnd, Result, ParseEquality);
  end;
end;

function TXPathParser.ParseEquality: TXPathExpr;
var
  Operation: TXPathOperator;
begin
  Result := ParseRelational;
  while IsSymbol('=') or IsSymbol('!=') do
  begin
    if IsSymbol('=') then
      Operation := OperatorEqual
    else
      Operation := OperatorNotEqual;
    Inc(FIndex);
    Result := TXPathBinaryExpr.Create(Operation, Result, ParseRelational);
  end;
end;

function TXPathParser.ParseRelational: TXPathExpr;
var
  Operation: TXPathOperator;
begin
  Result := ParseAdditive;
  while IsSymbol('<') or IsSymbol('<=') or IsSymbol('>') or IsSymbol('>=') do
  begin
    if IsSymbol('<') then
      Operation := OperatorLess
    else if IsSymbol('<=') then
      Operation := OperatorLessOrEqual
    else if IsSymbol('>') then
      Operation := OperatorGreater
    else
      Operation := OperatorGreaterOrEqual;
    Inc(FIndex);
    Result := TXPathBinaryExpr.Create(Operation, Result, ParseAdditive);
  end;
end;

function TXPathParser.ParseAdditive: TXPathExpr;
var
  Operation: TXPathOperator;
begin
  Result := ParseMultiplicative;
  while IsSymbol('+') or IsSymbol('-') do
  begin
    if IsSymbol('+') then
      Operation := OperatorAdd
    else
      Operation := OperatorSubtract;
    Inc(FIndex);
    Result := TXPathBinaryExpr.Create(Operation, Result, ParseMultiplicative);
  end;
end;

function TXPathParser.ParseMultiplicative: TXPathExpr;
var
  Operation: TXPathOperator;
begin
  Result := ParseUnary;
  while (Peek.Kind = TokenStar) or IsName('div') or IsName('mod') do
  begin
    if Peek.Kind = TokenStar then
      Operation := OperatorMultiply
    else if Peek.Text = 'div' then
      Operation := OperatorDivide
    else
      Operation := OperatorModulo;
    Inc(FIndex);
    Result := TXPathBinaryExpr.Create(Operation, Result, ParseUnary);
  end;
end;

function TXPathParser.ParseUnary: TXPathExpr;
begin
  if IsSymbol('-') then
  begin
    Inc(FIndex);
    Exit(TXPathNegateExpr.Create(ParseUnary()));
  end;
  Result := ParseUnion;
end;

function TXPathParser.ParseUnion: TXPathExpr;
begin
  Result := ParsePath;
  while IsSymbol('|') do
  begin
    Inc(FIndex);
    Result := TXPathBinaryExpr.Create(OperatorUnion, Result, ParsePath);
  end;
end;

{ A filter expression starts here (not a location path). }
function TXPathParser.StartsFilter: Boolean;
begin
  case Peek.Kind of
    TokenNumber, TokenLiteral, TokenVariable: Result := True;
    TokenSymbol: Result := Peek.Text = '(';
    TokenName: Result := IsSymbol('(', 1) and not IsNodeTypeName(Peek.Text);
  else
    Result := False;
  end;
end;

function DescendantOrSelfStep: TXPathStep;
begin
  Result := TXPathStep.Create;
  Result.Axis := AxisDescendantOrSelf;
  Result.Test := TestNode;
end;

procedure AddStep(Path: TXPathPathExpr; Step: TXPathStep);
begin
  Insert(Step, Path.Steps, Length(Path.Steps));
end;

function TXPathParser.ParsePath: TXPathExpr;
var
  Path: TXPathPathExpr;
  Filter: TXPathFilterExpr;
  Primary: TXPathExpr;
begin
  Path := TXPathPathExpr.Create;
  try
    if StartsFilter then
    begin
      Primary := ParsePrimary;
      if IsSymbol('[') then
      begin
        Filter := TXPathFilterExpr.Create;
        Filter.Primary := Primary;
        Primary := Filter;
        ParsePredicates(Filter.Predicates);
      end;
      if not IsSymbol('/') and not IsSymbol('//') then
      begin
        Path.Free;
        Exit(Primary);
      end;
      Path.Start := Primary;
      if IsSymbol('//') then
        AddStep(Path, DescendantOrSelfStep);
      Inc(FIndex);
      ParseRelativePath(Path);
    end
    else if IsSymbol('/') then
    begin
      Path.Absolute := True;
      Inc(FIndex);
      { "/" alone is the root; a step may follow. }
      if (Peek.Kind in [TokenName, TokenStar]) or IsSymbol('.') or IsSymbol('..') or IsSymbol('@') then
        ParseRelativePath(Path);
    end
    else if IsSymbol('//') then
    begin
      Path.Absolute := True;
      Inc(FIndex);
      AddStep(Path, DescendantOrSelfStep);
      ParseRelativePath(Path);
    end
    else
      ParseRelativePath(Path);
  except
    Path.Free;
    raise;
  end;
  Result := Path;
end;

procedure TXPathParser.ParseRelativePath(Path: TXPathPathExpr);
begin
  AddStep(Path, ParseStep);
  while IsSymbol('/') or IsSymbol('//') do
  begin
    if IsSymbol('//') then
      AddStep(Path, DescendantOrSelfStep);
    Inc(FIndex);
    AddStep(Path, ParseStep);
  end;
end;

function TXPathParser.ParseStep: TXPathStep;
var
  Axis: TXPathAxis;
  Found: Boolean;
  Name: string;
  Colon: Integer;
begin
  Result := TXPathStep.Create;
  try
    if IsSymbol('.') or IsSymbol('..') then
    begin
      if Peek.Text = '.' then
        Result.Axis := AxisSelf
      else
        Result.Axis := AxisParent;
      Result.Test := TestNode;
      Inc(FIndex);
      Exit;
    end;
    Result.Axis := AxisChild;
    if IsSymbol('@') then
    begin
      Result.Axis := AxisAttribute;
      Inc(FIndex);
    end
    else if (Peek.Kind = TokenName) and IsSymbol('::', 1) then
    begin
      Found := False;
      for Axis := Low(TXPathAxis) to High(TXPathAxis) do
        if AxisNames[Axis] = Peek.Text then
        begin
          Result.Axis := Axis;
          Found := True;
        end;
      if not Found then
        Fail('no axis "' + Peek.Text + '"');
      Inc(FIndex, 2);
    end;
    if Peek.Kind = TokenStar then
    begin
      Result.Test := TestAnyName;
      Inc(FIndex);
    end
    else if Peek.Kind = TokenName then
    begin
      Name := Peek.Text;
      Inc(FIndex);
      if IsNodeTypeName(Name) and IsSymbol('(') then
      begin
        Inc(FIndex);
        case Name of
          'comment': Result.Test := TestComment;
          'text': Result.Test := TestText;
          'node': Result.Test := TestNode;
        else
          begin
            Result.Test := TestProcessingInstruction;
            if Peek.Kind = TokenLiteral then
            begin
              Result.Name := Peek.Text;
              Inc(FIndex);
            end;
          end;
        end;
        Expect(')');
      end
      else if (Length(Name) > 2) and (Copy(Name, Length(Name) - 1, 2) = ':*') then
      begin
        Result.Test := TestPrefixAny;
        Result.Name := Copy(Name, 1, Length(Name) - 2);
      end
      else
      begin
        { A prefix is not looked up: names match by their local part. }
        Colon := Pos(':', Name);
        Result.Test := TestName;
        Result.Name := Copy(Name, Colon + 1, MaxInt);
      end;
    end
    else
      Fail('a step expected');
    ParsePredicates(Result.Predicates);
  except
    Result.Free;
    raise;
  end;
end;

procedure TXPathParser.ParsePredicates(var Predicates: TXPathPredicates);
begin
  while IsSymbol('[') do
  begin
    Inc(FIndex);
    Insert(ParseOr, Predicates, Length(Predicates));
    Expect(']');
  end;
end;

function TXPathParser.ParsePrimary: TXPathExpr;
begin
  case Peek.Kind of
    TokenNumber:
      begin
        Result := TXPathLiteralExpr.CreateNumber(Peek.Number);
        Inc(FIndex);
      end;
    TokenLiteral:
      begin
        Result := TXPathLiteralExpr.CreateString(Peek.Text);
        Inc(FIndex);
      end;
    TokenVariable:
      Fail('variables cannot be bound ($' + Peek.Text + ')');
    TokenName:
      Result := ParseFunctionCall;
  else
    begin
      Expect('(');
      Result := ParseOr;
      try
        Expect(')');
      except
        Result.Free;
        raise;
      end;
    end;
  end;
end;

function TXPathParser.ParseFunctionCall: TXPathExpr;
var
  Call: TXPathFunctionCall;
  Callee: TXPathFunction;
begin
  if not FindXPathFunction(Peek.Text, Callee) then
    Fail('no function "' + Peek.Text + '"');
  Inc(FIndex);
  Expect('(');
  Call := TXPathFunctionCall.Create;
  try
    Call.Callee := Callee;
    if not IsSymbol(')') then
    begin
      Insert(ParseOr, Call.Arguments, Length(Call.Arguments));
      while IsSymbol(',') do
      begin
        Inc(FIndex);
        Insert(ParseOr, Call.Arguments, Length(Call.Arguments));
      end;
    end;
    Expect(')');
    if not XPathArgumentsFit(Callee, Length(Call.Arguments)) then
      Fail('the wrong number of arguments for ' + Peek.Text);
  except
    Call.Free;
    raise;
  end;
  Result := Call;
end;

function ParseXPath(const Text: string): TXPathExpr;
var
  Parser: TXPathParser;
begin
  Parser := TXPathParser.Create;
  try
    Result := Parser.Parse(Text);
  finally
    Parser.Free;
  end;
end;

end.
