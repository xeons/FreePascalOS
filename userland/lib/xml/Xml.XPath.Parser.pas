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
  The XPath 1.0 parser: tokens into a syntax tree, by recursive descent
  over the grammar of the recommendation, lowest precedence first:

    or, and, = !=, < <= > >=, + -, * div mod, unary -, |, paths

  A path starts at the root ("/", "//"), at a filter expression (a
  variable, a parenthesized expression, a literal, a number or a
  function call, with predicates) or at the context node; "//" stands
  for /descendant-or-self::node()/, "." for self::node() and ".." for
  parent::node(). Core functions are bound now; other names are looked
  up in the environment when evaluated. Nesting is limited, so a
  hostile expression cannot exhaust the stack.
}
unit Xml.XPath.Parser;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.XPath.Context,
  Xml.XPath.Axes,
  Xml.XPath.Lexer,
  Xml.XPath.Syntax;

{ The syntax tree of Expression (the caller frees it). }
function ParseXPath(const Expression: string): TXPathNode;

implementation

uses
  Xml.XPath.Functions;

const
  MaximumNesting = 1000;

type
  TXPathParser = class
  private
    FExpression: string;
    FTokens: TXPathTokens;
    FIndex: Integer;
    FNesting: Integer;
    function Token: TXPathToken; inline;
    function IsOperator(const Text: string): Boolean;
    procedure Fail(const Reason: string);
    procedure Expect(Kind: TXPathTokenKind; const What: string);
    procedure Enter;
    function ParseOr: TXPathNode;
    function ParseAnd: TXPathNode;
    function ParseEquality: TXPathNode;
    function ParseRelational: TXPathNode;
    function ParseAdditive: TXPathNode;
    function ParseMultiplicative: TXPathNode;
    function ParseUnary: TXPathNode;
    function ParseUnion: TXPathNode;
    function ParsePathExpression: TXPathNode;
    function ParsePrimary: TXPathNode;
    function ParseLocationPath: TXPathNode;
    procedure ParseRelativeSteps(Path: TXPathPath);
    function ParseStep: TXPathStep;
    procedure ParsePredicates(var Predicates: TXPathNodes);
    function StartsStep: Boolean;
  public
    function Parse(const Expression: string): TXPathNode;
  end;

function NodeStep(Axis: TXPathAxis): TXPathStep;
begin
  Result := TXPathStep.Create;
  Result.Axis := Axis;
  Result.Test.Kind := ntNode;
end;

procedure AddStep(Path: TXPathPath; Step: TXPathStep);
begin
  SetLength(Path.Steps, Length(Path.Steps) + 1);
  Path.Steps[High(Path.Steps)] := Step;
end;

function TXPathParser.Token: TXPathToken;
begin
  Result := FTokens[FIndex];
end;

function TXPathParser.IsOperator(const Text: string): Boolean;
begin
  Result := (FTokens[FIndex].Kind = xtOperator) and (FTokens[FIndex].Text = Text);
end;

procedure TXPathParser.Fail(const Reason: string);
begin
  raise EXPathError.CreateXPath(Reason + ' at ' + IntToStr(FTokens[FIndex].Position) + ' in "' + FExpression + '"');
end;

procedure TXPathParser.Expect(Kind: TXPathTokenKind; const What: string);
begin
  if FTokens[FIndex].Kind <> Kind then
    Fail(What + ' expected');
  Inc(FIndex);
end;

procedure TXPathParser.Enter;
begin
  Inc(FNesting);
  if FNesting > MaximumNesting then
    Fail('the expression nests too deeply');
end;

function TXPathParser.Parse(const Expression: string): TXPathNode;
begin
  FExpression := Expression;
  FTokens := TokenizeXPath(Expression);
  FIndex := 0;
  FNesting := 0;
  if Token.Kind = xtEnd then
    Fail('an expression expected');
  Result := ParseOr;
  if Token.Kind <> xtEnd then
  begin
    Result.Free;
    Fail('unexpected "' + Token.Text + '"');
  end;
end;

function TXPathParser.ParseOr: TXPathNode;
var
  Saved: Integer;
begin
  Saved := FNesting;
  Enter;
  Result := ParseAnd;
  try
    while IsOperator('or') do
    begin
      Inc(FIndex);
      { A chain of operators makes a tree as deep as it is long. }
      Enter;
      Result := TXPathBinary.Create(opOr, Result, nil);
      TXPathBinary(Result).Right := ParseAnd;
    end;
  except
    Result.Free;
    raise;
  end;
  FNesting := Saved;
end;

function TXPathParser.ParseAnd: TXPathNode;
var
  Saved: Integer;
begin
  Saved := FNesting;
  Result := ParseEquality;
  try
    while IsOperator('and') do
    begin
      Inc(FIndex);
      { A chain of operators makes a tree as deep as it is long. }
      Enter;
      Result := TXPathBinary.Create(opAnd, Result, nil);
      TXPathBinary(Result).Right := ParseEquality;
    end;
  except
    Result.Free;
    raise;
  end;
  FNesting := Saved;
end;

function TXPathParser.ParseEquality: TXPathNode;
var
  Saved: Integer;
  Operator_: TXPathOperator;
begin
  Saved := FNesting;
  Result := ParseRelational;
  try
    while IsOperator('=') or IsOperator('!=') do
    begin
      if Token.Text = '=' then
        Operator_ := opEqual
      else
        Operator_ := opNotEqual;
      Inc(FIndex);
      { A chain of operators makes a tree as deep as it is long. }
      Enter;
      Result := TXPathBinary.Create(Operator_, Result, nil);
      TXPathBinary(Result).Right := ParseRelational;
    end;
  except
    Result.Free;
    raise;
  end;
  FNesting := Saved;
end;

function TXPathParser.ParseRelational: TXPathNode;
var
  Saved: Integer;
  Operator_: TXPathOperator;
begin
  Saved := FNesting;
  Result := ParseAdditive;
  try
    while IsOperator('<') or IsOperator('<=') or IsOperator('>') or IsOperator('>=') do
    begin
      case Token.Text of
        '<': Operator_ := opLess;
        '<=': Operator_ := opLessOrEqual;
        '>': Operator_ := opGreater;
      else
        Operator_ := opGreaterOrEqual;
      end;
      Inc(FIndex);
      { A chain of operators makes a tree as deep as it is long. }
      Enter;
      Result := TXPathBinary.Create(Operator_, Result, nil);
      TXPathBinary(Result).Right := ParseAdditive;
    end;
  except
    Result.Free;
    raise;
  end;
  FNesting := Saved;
end;

function TXPathParser.ParseAdditive: TXPathNode;
var
  Saved: Integer;
  Operator_: TXPathOperator;
begin
  Saved := FNesting;
  Result := ParseMultiplicative;
  try
    while IsOperator('+') or IsOperator('-') do
    begin
      if Token.Text = '+' then
        Operator_ := opPlus
      else
        Operator_ := opMinus;
      Inc(FIndex);
      { A chain of operators makes a tree as deep as it is long. }
      Enter;
      Result := TXPathBinary.Create(Operator_, Result, nil);
      TXPathBinary(Result).Right := ParseMultiplicative;
    end;
  except
    Result.Free;
    raise;
  end;
  FNesting := Saved;
end;

function TXPathParser.ParseMultiplicative: TXPathNode;
var
  Saved: Integer;
  Operator_: TXPathOperator;
begin
  Saved := FNesting;
  Result := ParseUnary;
  try
    while IsOperator('*') or IsOperator('div') or IsOperator('mod') do
    begin
      case Token.Text of
        '*': Operator_ := opMultiply;
        'div': Operator_ := opDivide;
      else
        Operator_ := opModulo;
      end;
      Inc(FIndex);
      { A chain of operators makes a tree as deep as it is long. }
      Enter;
      Result := TXPathBinary.Create(Operator_, Result, nil);
      TXPathBinary(Result).Right := ParseUnary;
    end;
  except
    Result.Free;
    raise;
  end;
  FNesting := Saved;
end;

function TXPathParser.ParseUnary: TXPathNode;
begin
  if IsOperator('-') then
  begin
    Enter;
    Inc(FIndex);
    Result := TXPathNegate.Create(ParseUnary());
    Dec(FNesting);
    Exit;
  end;
  Result := ParseUnion;
end;

function TXPathParser.ParseUnion: TXPathNode;
var
  Saved: Integer;
begin
  Saved := FNesting;
  Result := ParsePathExpression;
  try
    while IsOperator('|') do
    begin
      Inc(FIndex);
      { A chain of operators makes a tree as deep as it is long. }
      Enter;
      Result := TXPathBinary.Create(opUnion, Result, nil);
      TXPathBinary(Result).Right := ParsePathExpression;
    end;
  except
    Result.Free;
    raise;
  end;
  FNesting := Saved;
end;

function TXPathParser.ParsePathExpression: TXPathNode;
var
  Filter: TXPathNode;
  Path: TXPathPath;
begin
  if not (Token.Kind in [xtVariable, xtLeftParen, xtLiteral, xtNumber, xtFunctionName]) then
    Exit(ParseLocationPath);
  Filter := ParsePrimary;
  try
    if Token.Kind = xtLeftBracket then
    begin
      Filter := TXPathFilter.Create(Filter);
      ParsePredicates(TXPathFilter(Filter).Predicates);
    end;
  except
    Filter.Free;
    raise;
  end;
  if not (IsOperator('/') or IsOperator('//')) then
    Exit(Filter);
  Path := TXPathPath.Create;
  Path.Start := Filter;
  try
    if IsOperator('//') then
      AddStep(Path, NodeStep(axDescendantOrSelf));
    Inc(FIndex);
    ParseRelativeSteps(Path);
  except
    Path.Free;
    raise;
  end;
  Result := Path;
end;

function TXPathParser.ParsePrimary: TXPathNode;
var
  Call: TXPathFunctionCall;
begin
  case Token.Kind of
    xtVariable:
      begin
        Result := TXPathVariable.Create(Token.Text);
        Inc(FIndex);
      end;
    xtLiteral:
      begin
        Result := TXPathLiteral.Create(Token.Text);
        Inc(FIndex);
      end;
    xtNumber:
      begin
        Result := TXPathNumber.Create(Token.Number);
        Inc(FIndex);
      end;
    xtLeftParen:
      begin
        Inc(FIndex);
        Result := ParseOr;
        if Token.Kind <> xtRightParen then
        begin
          Result.Free;
          Fail('")" expected');
        end;
        Inc(FIndex);
      end;
    xtFunctionName:
      begin
        Enter;
        Call := TXPathFunctionCall.Create(Token.Text, FindCoreFunction(Token.Text));
        try
          Inc(FIndex);
          Expect(xtLeftParen, '"("');
          if Token.Kind <> xtRightParen then
            while True do
            begin
              SetLength(Call.Arguments, Length(Call.Arguments) + 1);
              Call.Arguments[High(Call.Arguments)] := ParseOr;
              if Token.Kind = xtComma then
                Inc(FIndex)
              else
                Break;
            end;
          Expect(xtRightParen, '")"');
        except
          Call.Free;
          raise;
        end;
        Dec(FNesting);
        Result := Call;
      end;
  else
    begin
      Fail('an expression expected');
      Result := nil;
    end;
  end;
end;

function TXPathParser.StartsStep: Boolean;
begin
  Result := Token.Kind in [xtDot, xtDotDot, xtAt, xtAxisName, xtNameTest, xtNodeType];
end;

function TXPathParser.ParseLocationPath: TXPathNode;
var
  Path: TXPathPath;
begin
  Path := TXPathPath.Create;
  try
    if IsOperator('/') then
    begin
      Path.Absolute := True;
      Inc(FIndex);
      if StartsStep then
        ParseRelativeSteps(Path);
    end
    else if IsOperator('//') then
    begin
      Path.Absolute := True;
      Inc(FIndex);
      AddStep(Path, NodeStep(axDescendantOrSelf));
      ParseRelativeSteps(Path);
    end
    else
      ParseRelativeSteps(Path);
  except
    Path.Free;
    raise;
  end;
  Result := Path;
end;

procedure TXPathParser.ParseRelativeSteps(Path: TXPathPath);
begin
  while True do
  begin
    if not StartsStep then
      Fail('a location step expected');
    AddStep(Path, ParseStep);
    if IsOperator('/') then
      Inc(FIndex)
    else if IsOperator('//') then
    begin
      Inc(FIndex);
      AddStep(Path, NodeStep(axDescendantOrSelf));
    end
    else
      Break;
  end;
end;

function TXPathParser.ParseStep: TXPathStep;
var
  Axis: TXPathAxis;
begin
  if Token.Kind = xtDot then
  begin
    Inc(FIndex);
    Exit(NodeStep(axSelf));
  end;
  if Token.Kind = xtDotDot then
  begin
    Inc(FIndex);
    Exit(NodeStep(axParent));
  end;
  Axis := axChild;
  if Token.Kind = xtAxisName then
  begin
    if not AxisFromName(Token.Text, Axis) then
      Fail('there is no axis "' + Token.Text + '"');
    Inc(FIndex);
    Expect(xtColonColon, '"::"');
  end
  else if Token.Kind = xtAt then
  begin
    Axis := axAttribute;
    Inc(FIndex);
  end;
  Result := TXPathStep.Create;
  try
    Result.Axis := Axis;
    case Token.Kind of
      xtNameTest:
        begin
          Result.Test.Prefix := Token.Prefix;
          Result.Test.LocalName := Token.LocalName;
          if Token.LocalName = '*' then
          begin
            if Token.Prefix = '' then
              Result.Test.Kind := ntAnyName
            else
              Result.Test.Kind := ntNamespaceAnyName;
          end
          else
            Result.Test.Kind := ntName;
          Inc(FIndex);
        end;
      xtNodeType:
        begin
          case Token.Text of
            'comment': Result.Test.Kind := ntComment;
            'text': Result.Test.Kind := ntText;
            'processing-instruction': Result.Test.Kind := ntProcessingInstruction;
          else
            Result.Test.Kind := ntNode;
          end;
          Inc(FIndex);
          Expect(xtLeftParen, '"("');
          if (Result.Test.Kind = ntProcessingInstruction) and (Token.Kind = xtLiteral) then
          begin
            Result.Test.Target := Token.Text;
            Inc(FIndex);
          end;
          Expect(xtRightParen, '")"');
        end;
    else
      Fail('a node test expected');
    end;
    ParsePredicates(Result.Predicates);
  except
    Result.Free;
    raise;
  end;
end;

procedure TXPathParser.ParsePredicates(var Predicates: TXPathNodes);
begin
  while Token.Kind = xtLeftBracket do
  begin
    Inc(FIndex);
    SetLength(Predicates, Length(Predicates) + 1);
    Predicates[High(Predicates)] := nil;
    Predicates[High(Predicates)] := ParseOr;
    Expect(xtRightBracket, '"]"');
  end;
end;

function ParseXPath(const Expression: string): TXPathNode;
var
  Parser: TXPathParser;
begin
  Parser := TXPathParser.Create;
  try
    Result := Parser.Parse(Expression);
  finally
    Parser.Free;
  end;
end;

end.
