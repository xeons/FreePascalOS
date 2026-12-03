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
  The syntax tree of an XPath 1.0 expression, which evaluates itself:
  literals, numbers, variable references, function calls, the
  operators (or, and, the comparisons with XPath's rules for node-sets,
  arithmetic, unary minus, union), filter expressions and location
  paths made of steps (an axis, a node test and predicates).

  A step's predicates count positions in the axis's order; a filter
  expression's in document order. Every step's result is a node-set in
  document order without duplicates.
}
unit Xml.XPath.Syntax;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Math,
  Xml.Dom,
  Xml.XPath.Values,
  Xml.XPath.Context,
  Xml.XPath.Axes;

type
  TXPathOperator = (opOr, opAnd, opEqual, opNotEqual, opLess, opLessOrEqual, opGreater, opGreaterOrEqual,
    opPlus, opMinus, opMultiply, opDivide, opModulo, opUnion);

  TXPathNode = class
  public
    function Evaluate(const Context: TXPathContext): TXPathValue; virtual; abstract;
  end;
  TXPathNodes = array of TXPathNode;

  TXPathLiteral = class(TXPathNode)
  public
    Value: string;
    constructor Create(const AValue: string);
    function Evaluate(const Context: TXPathContext): TXPathValue; override;
  end;

  TXPathNumber = class(TXPathNode)
  public
    Value: Double;
    constructor Create(AValue: Double);
    function Evaluate(const Context: TXPathContext): TXPathValue; override;
  end;

  TXPathVariable = class(TXPathNode)
  public
    Name: string;
    constructor Create(const AName: string);
    function Evaluate(const Context: TXPathContext): TXPathValue; override;
  end;

  TXPathBinary = class(TXPathNode)
  public
    Operator_: TXPathOperator;
    Left, Right: TXPathNode;
    constructor Create(AOperator: TXPathOperator; ALeft, ARight: TXPathNode);
    destructor Destroy; override;
    function Evaluate(const Context: TXPathContext): TXPathValue; override;
  end;

  TXPathNegate = class(TXPathNode)
  public
    Operand: TXPathNode;
    constructor Create(AOperand: TXPathNode);
    destructor Destroy; override;
    function Evaluate(const Context: TXPathContext): TXPathValue; override;
  end;

  TXPathFunctionCall = class(TXPathNode)
  public
    Name: string;
    Arguments: TXPathNodes;
    { The core function, nil for one the environment supplies. }
    Callee: TXPathFunction;
    constructor Create(const AName: string; ACallee: TXPathFunction);
    destructor Destroy; override;
    function Evaluate(const Context: TXPathContext): TXPathValue; override;
  end;

  TXPathStep = class
  public
    Axis: TXPathAxis;
    Test: TXPathNodeTest;
    Predicates: TXPathNodes;
    destructor Destroy; override;
  end;
  TXPathSteps = array of TXPathStep;

  TXPathFilter = class(TXPathNode)
  public
    Primary: TXPathNode;
    Predicates: TXPathNodes;
    constructor Create(APrimary: TXPathNode);
    destructor Destroy; override;
    function Evaluate(const Context: TXPathContext): TXPathValue; override;
  end;

  TXPathPath = class(TXPathNode)
  public
    { From the root (a leading "/"). }
    Absolute: Boolean;
    { A filter expression the path starts from, nil for the context
      node (or the root). }
    Start: TXPathNode;
    Steps: TXPathSteps;
    destructor Destroy; override;
    function Evaluate(const Context: TXPathContext): TXPathValue; override;
  end;

{ XPath's comparison of two values by Operator (=, !=, <, <=, >, >=). }
function CompareXPathValues(Operator_: TXPathOperator; const A, B: TXPathValue): Boolean;
{ Keeps the nodes of Nodes[0 .. Count - 1] (in the order positions
  count in) that every predicate accepts. }
procedure FilterByPredicates(var Nodes: TXmlNodeArray; var Count: Integer; const Predicates: TXPathNodes;
  Environment: TXPathEnvironment);

implementation

procedure FreeNodes(const Nodes: TXPathNodes);
var
  Index: Integer;
begin
  for Index := 0 to High(Nodes) do
    Nodes[Index].Free;
end;

constructor TXPathLiteral.Create(const AValue: string);
begin
  inherited Create;
  Value := AValue;
end;

function TXPathLiteral.Evaluate(const Context: TXPathContext): TXPathValue;
begin
  Result := StringXPathValue(Value);
end;

constructor TXPathNumber.Create(AValue: Double);
begin
  inherited Create;
  Value := AValue;
end;

function TXPathNumber.Evaluate(const Context: TXPathContext): TXPathValue;
begin
  Result := NumberXPathValue(Value);
end;

constructor TXPathVariable.Create(const AName: string);
begin
  inherited Create;
  Name := AName;
end;

function TXPathVariable.Evaluate(const Context: TXPathContext): TXPathValue;
begin
  if Context.Environment = nil then
    raise EXPathError.CreateXPath('the variable $' + Name + ' is not set');
  Result := Context.Environment.GetVariable(Name);
end;

constructor TXPathBinary.Create(AOperator: TXPathOperator; ALeft, ARight: TXPathNode);
begin
  inherited Create;
  Operator_ := AOperator;
  Left := ALeft;
  Right := ARight;
end;

destructor TXPathBinary.Destroy;
begin
  Left.Free;
  Right.Free;
  inherited Destroy;
end;

function CompareAtoms(Operator_: TXPathOperator; const A, B: TXPathValue): Boolean;
var
  X, Y: Double;
begin
  if Operator_ in [opEqual, opNotEqual] then
  begin
    if (A.Kind = xvBoolean) or (B.Kind = xvBoolean) then
      Result := XPathToBoolean(A) = XPathToBoolean(B)
    else if (A.Kind = xvNumber) or (B.Kind = xvNumber) then
    begin
      X := XPathToNumber(A);
      Y := XPathToNumber(B);
      Result := not IsNan(X) and not IsNan(Y) and (X = Y);
    end
    else
      Result := XPathToString(A) = XPathToString(B);
    if Operator_ = opNotEqual then
      Result := not Result;
    Exit;
  end;
  X := XPathToNumber(A);
  Y := XPathToNumber(B);
  if IsNan(X) or IsNan(Y) then
    Exit(False);
  case Operator_ of
    opLess: Result := X < Y;
    opLessOrEqual: Result := X <= Y;
    opGreater: Result := X > Y;
    opGreaterOrEqual: Result := X >= Y;
  else
    Result := False;
  end;
end;

function Mirrored(Operator_: TXPathOperator): TXPathOperator;
begin
  case Operator_ of
    opLess: Result := opGreater;
    opLessOrEqual: Result := opGreaterOrEqual;
    opGreater: Result := opLess;
    opGreaterOrEqual: Result := opLessOrEqual;
  else
    Result := Operator_;
  end;
end;

function CompareXPathValues(Operator_: TXPathOperator; const A, B: TXPathValue): Boolean;
var
  Index, Other: Integer;
  Strings: array of TXPathValue;
  Item: TXPathValue;
begin
  if (A.Kind = xvNodeSet) and (B.Kind = xvNodeSet) then
  begin
    Strings := nil;
    SetLength(Strings, Length(B.Nodes));
    for Other := 0 to High(B.Nodes) do
      Strings[Other] := StringXPathValue(NodeStringValue(B.Nodes[Other]));
    for Index := 0 to High(A.Nodes) do
    begin
      Item := StringXPathValue(NodeStringValue(A.Nodes[Index]));
      for Other := 0 to High(Strings) do
        if CompareAtoms(Operator_, Item, Strings[Other]) then
          Exit(True);
    end;
    Exit(False);
  end;
  if B.Kind = xvNodeSet then
    Exit(CompareXPathValues(Mirrored(Operator_), B, A));
  if A.Kind = xvNodeSet then
  begin
    if B.Kind = xvBoolean then
      Exit(CompareAtoms(Operator_, BooleanXPathValue(A.Nodes <> nil), B));
    for Index := 0 to High(A.Nodes) do
    begin
      if B.Kind = xvNumber then
        Item := NumberXPathValue(XPathStringToNumber(NodeStringValue(A.Nodes[Index])))
      else
        Item := StringXPathValue(NodeStringValue(A.Nodes[Index]));
      if CompareAtoms(Operator_, Item, B) then
        Exit(True);
    end;
    Exit(False);
  end;
  Result := CompareAtoms(Operator_, A, B);
end;

function XPathModulo(X, Y: Double): Double;
begin
  if IsNan(X) or IsNan(Y) or IsInfinite(X) or (Y = 0) then
    Exit(NaN);
  if IsInfinite(Y) then
    Exit(X);
  Result := X - Y * Int(X / Y);
end;

function XPathDivide(X, Y: Double): Double;
begin
  if IsNan(X) or IsNan(Y) then
    Exit(NaN);
  if Y = 0 then
  begin
    if X = 0 then
      Exit(NaN);
    { The sign of a zero divisor counts (-0 gives the other infinity). }
    if (X > 0) <> (PInt64(@Y)^ < 0) then
      Exit(Infinity);
    Exit(NegInfinity);
  end;
  Result := X / Y;
end;

function TXPathBinary.Evaluate(const Context: TXPathContext): TXPathValue;
var
  A, B: TXPathValue;
  X, Y: Double;
begin
  case Operator_ of
    opOr:
      begin
        if XPathToBoolean(Left.Evaluate(Context)) then
          Exit(BooleanXPathValue(True));
        Exit(BooleanXPathValue(XPathToBoolean(Right.Evaluate(Context))));
      end;
    opAnd:
      begin
        if not XPathToBoolean(Left.Evaluate(Context)) then
          Exit(BooleanXPathValue(False));
        Exit(BooleanXPathValue(XPathToBoolean(Right.Evaluate(Context))));
      end;
  end;
  A := Left.Evaluate(Context);
  B := Right.Evaluate(Context);
  case Operator_ of
    opEqual, opNotEqual, opLess, opLessOrEqual, opGreater, opGreaterOrEqual:
      Result := BooleanXPathValue(CompareXPathValues(Operator_, A, B));
    opUnion:
      begin
        if (A.Kind <> xvNodeSet) or (B.Kind <> xvNodeSet) then
          raise EXPathError.CreateXPath('"|" joins node-sets only');
        Result := NodeSetValue(UnionNodes(A.Nodes, B.Nodes));
      end;
  else
    begin
      X := XPathToNumber(A);
      Y := XPathToNumber(B);
      case Operator_ of
        opPlus: Result := NumberXPathValue(X + Y);
        opMinus: Result := NumberXPathValue(X - Y);
        opMultiply: Result := NumberXPathValue(X * Y);
        opDivide: Result := NumberXPathValue(XPathDivide(X, Y));
        opModulo: Result := NumberXPathValue(XPathModulo(X, Y));
      end;
    end;
  end;
end;

constructor TXPathNegate.Create(AOperand: TXPathNode);
begin
  inherited Create;
  Operand := AOperand;
end;

destructor TXPathNegate.Destroy;
begin
  Operand.Free;
  inherited Destroy;
end;

function TXPathNegate.Evaluate(const Context: TXPathContext): TXPathValue;
begin
  Result := NumberXPathValue(-XPathToNumber(Operand.Evaluate(Context)));
end;

constructor TXPathFunctionCall.Create(const AName: string; ACallee: TXPathFunction);
begin
  inherited Create;
  Name := AName;
  Callee := ACallee;
end;

destructor TXPathFunctionCall.Destroy;
begin
  FreeNodes(Arguments);
  inherited Destroy;
end;

function TXPathFunctionCall.Evaluate(const Context: TXPathContext): TXPathValue;
var
  Values: TXPathArguments;
  Index: Integer;
  Target: TXPathFunction;
begin
  Target := Callee;
  if (Target = nil) and (Context.Environment <> nil) then
    Target := Context.Environment.FindFunction(Name);
  if Target = nil then
    raise EXPathError.CreateXPath('there is no function ' + Name + '()');
  Values := nil;
  SetLength(Values, Length(Arguments));
  for Index := 0 to High(Arguments) do
    Values[Index] := Arguments[Index].Evaluate(Context);
  Result := Target(Context, Values);
end;

destructor TXPathStep.Destroy;
begin
  FreeNodes(Predicates);
  inherited Destroy;
end;

procedure FilterByPredicates(var Nodes: TXmlNodeArray; var Count: Integer; const Predicates: TXPathNodes;
  Environment: TXPathEnvironment);
var
  PredicateIndex, Index, Kept, Size: Integer;
  Value: TXPathValue;
  Keep: Boolean;
begin
  for PredicateIndex := 0 to High(Predicates) do
  begin
    Size := Count;
    Kept := 0;
    for Index := 0 to Size - 1 do
    begin
      Value := Predicates[PredicateIndex].Evaluate(MakeContext(Nodes[Index], Index + 1, Size, Environment));
      if Value.Kind = xvNumber then
        Keep := Value.NumberValue = Index + 1
      else
        Keep := XPathToBoolean(Value);
      if Keep then
      begin
        Nodes[Kept] := Nodes[Index];
        Inc(Kept);
      end;
    end;
    Count := Kept;
  end;
end;

constructor TXPathFilter.Create(APrimary: TXPathNode);
begin
  inherited Create;
  Primary := APrimary;
end;

destructor TXPathFilter.Destroy;
begin
  Primary.Free;
  FreeNodes(Predicates);
  inherited Destroy;
end;

function TXPathFilter.Evaluate(const Context: TXPathContext): TXPathValue;
var
  Nodes: TXmlNodeArray;
  Count: Integer;
begin
  Result := Primary.Evaluate(Context);
  if Predicates = nil then
    Exit;
  if Result.Kind <> xvNodeSet then
    raise EXPathError.CreateXPath('only a node-set can have predicates');
  Nodes := Copy(Result.Nodes);
  Count := Length(Nodes);
  FilterByPredicates(Nodes, Count, Predicates, Context.Environment);
  SetLength(Nodes, Count);
  Result := NodeSetValue(Nodes);
end;

destructor TXPathPath.Destroy;
var
  Index: Integer;
begin
  Start.Free;
  for Index := 0 to High(Steps) do
    Steps[Index].Free;
  inherited Destroy;
end;

function ApplyStep(Step: TXPathStep; const Input: TXmlNodeArray; Environment: TXPathEnvironment): TXmlNodeArray;
var
  Index, Count, ResultCount, Part: Integer;
  Found: TXmlNodeArray;
  Test: TXPathNodeTest;
begin
  Result := nil;
  ResultCount := 0;
  Found := nil;
  { A name test's prefix is the environment's to bind. }
  Test := Step.Test;
  if Test.Prefix <> '' then
  begin
    if Environment = nil then
      raise EXPathError.CreateXPath('the prefix "' + Test.Prefix + '" is not bound to a namespace');
    Test.NamespaceUri := Environment.ResolvePrefix(Test.Prefix);
  end;
  for Index := 0 to High(Input) do
  begin
    Count := 0;
    CollectAxis(Input[Index], Step.Axis, Test, Environment, Found, Count);
    if Step.Predicates <> nil then
      FilterByPredicates(Found, Count, Step.Predicates, Environment);
    if ResultCount + Count > Length(Result) then
      SetLength(Result, (ResultCount + Count) * 2);
    for Part := 0 to Count - 1 do
      Result[ResultCount + Part] := Found[Part];
    Inc(ResultCount, Count);
  end;
  SetLength(Result, ResultCount);
  if (Length(Input) > 1) or IsReverseAxis(Step.Axis) then
    SortDocumentOrder(Result);
end;

function TXPathPath.Evaluate(const Context: TXPathContext): TXPathValue;
var
  Nodes: TXmlNodeArray;
  Root, Parent: TXmlNode;
  Index: Integer;
begin
  Nodes := nil;
  if Start <> nil then
  begin
    Result := Start.Evaluate(Context);
    if Result.Kind <> xvNodeSet then
      raise EXPathError.CreateXPath('a path can only continue from a node-set');
    Nodes := Result.Nodes;
  end
  else if Absolute then
  begin
    Root := Context.Node;
    Parent := XPathParent(Root);
    while Parent <> nil do
    begin
      Root := Parent;
      Parent := XPathParent(Root);
    end;
    SetLength(Nodes, 1);
    Nodes[0] := Root;
  end
  else
  begin
    SetLength(Nodes, 1);
    Nodes[0] := Context.Node;
  end;
  for Index := 0 to High(Steps) do
  begin
    Nodes := ApplyStep(Steps[Index], Nodes, Context.Environment);
    if Nodes = nil then
      Break;
  end;
  Result := NodeSetValue(Nodes);
end;

end.
