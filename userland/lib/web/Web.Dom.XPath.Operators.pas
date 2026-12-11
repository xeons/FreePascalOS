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
  XPath 1.0's operators (sections 3.3 to 3.5) and literals: "or" and
  "and" (short-circuit), the comparisons with their conversions (a
  node-set compares each of its nodes' string values: "=" holds when one
  pair does), arithmetic on numbers (IEEE 754, "mod" truncating like
  ECMAScript's %), unary minus and "|".
}
unit Web.Dom.XPath.Operators;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom.XPath.Values;

type
  TXPathOperator = (OperatorOr, OperatorAnd, OperatorEqual, OperatorNotEqual, OperatorLess, OperatorLessOrEqual,
    OperatorGreater, OperatorGreaterOrEqual, OperatorAdd, OperatorSubtract, OperatorMultiply, OperatorDivide,
    OperatorModulo, OperatorUnion);

  TXPathBinaryExpr = class(TXPathExpr)
  public
    Operation: TXPathOperator;
    Left, Right: TXPathExpr;
    constructor Create(AOperation: TXPathOperator; ALeft, ARight: TXPathExpr);
    destructor Destroy; override;
    function Evaluate(constref Context: TXPathContext): TXPathValue; override;
  end;

  TXPathNegateExpr = class(TXPathExpr)
  public
    Operand: TXPathExpr;
    constructor Create(AOperand: TXPathExpr);
    destructor Destroy; override;
    function Evaluate(constref Context: TXPathContext): TXPathValue; override;
  end;

  TXPathLiteralExpr = class(TXPathExpr)
  public
    Value: TXPathValue;
    constructor CreateString(const Text: string);
    constructor CreateNumber(Number: Double);
    function Evaluate(constref Context: TXPathContext): TXPathValue; override;
  end;

implementation

uses
  Math;

constructor TXPathBinaryExpr.Create(AOperation: TXPathOperator; ALeft, ARight: TXPathExpr);
begin
  inherited Create;
  Operation := AOperation;
  Left := ALeft;
  Right := ARight;
end;

destructor TXPathBinaryExpr.Destroy;
begin
  Left.Free;
  Right.Free;
  inherited Destroy;
end;

function CompareNumbers(Operation: TXPathOperator; A, B: Double): Boolean;
begin
  { NaN compares false but for "!=". }
  if IsNan(A) or IsNan(B) then
    Exit(Operation = OperatorNotEqual);
  case Operation of
    OperatorEqual: Result := A = B;
    OperatorNotEqual: Result := A <> B;
    OperatorLess: Result := A < B;
    OperatorLessOrEqual: Result := A <= B;
    OperatorGreater: Result := A > B;
  else
    Result := A >= B;
  end;
end;

{ Two values neither of which is a node-set. }
function CompareAtoms(Operation: TXPathOperator; constref A, B: TXPathValue): Boolean;
begin
  if Operation in [OperatorEqual, OperatorNotEqual] then
  begin
    if (A.Kind = XPathBoolean) or (B.Kind = XPathBoolean) then
      Result := (XPathToBoolean(A) = XPathToBoolean(B)) = (Operation = OperatorEqual)
    else if (A.Kind = XPathNumber) or (B.Kind = XPathNumber) then
      Result := CompareNumbers(Operation, XPathToNumber(A), XPathToNumber(B))
    else
      Result := (XPathToString(A) = XPathToString(B)) = (Operation = OperatorEqual);
  end
  else
    Result := CompareNumbers(Operation, XPathToNumber(A), XPathToNumber(B));
end;

function Compare(Operation: TXPathOperator; constref A, B: TXPathValue): Boolean;
var
  Index, Other: Integer;
  Item: TXPathValue;
begin
  if (A.Kind = XPathNodeSet) and (B.Kind = XPathNodeSet) then
  begin
    for Index := 0 to High(A.Nodes) do
      for Other := 0 to High(B.Nodes) do
        if CompareAtoms(Operation, StringValue(XPathNodeString(A.Nodes[Index])),
          StringValue(XPathNodeString(B.Nodes[Other]))) then
          Exit(True);
    Exit(False);
  end;
  if A.Kind = XPathNodeSet then
  begin
    { Against a boolean the node-set is a boolean too. }
    if B.Kind = XPathBoolean then
      Exit(CompareAtoms(Operation, BooleanValue(XPathToBoolean(A)), B));
    for Index := 0 to High(A.Nodes) do
    begin
      Item := StringValue(XPathNodeString(A.Nodes[Index]));
      if B.Kind = XPathNumber then
        Item := NumberValue(XPathToNumber(Item));
      if CompareAtoms(Operation, Item, B) then
        Exit(True);
    end;
    Exit(False);
  end;
  if B.Kind = XPathNodeSet then
  begin
    if A.Kind = XPathBoolean then
      Exit(CompareAtoms(Operation, A, BooleanValue(XPathToBoolean(B))));
    for Index := 0 to High(B.Nodes) do
    begin
      Item := StringValue(XPathNodeString(B.Nodes[Index]));
      if A.Kind = XPathNumber then
        Item := NumberValue(XPathToNumber(Item));
      if CompareAtoms(Operation, A, Item) then
        Exit(True);
    end;
    Exit(False);
  end;
  Result := CompareAtoms(Operation, A, B);
end;

function Modulo(A, B: Double): Double;
begin
  if IsNan(A) or IsNan(B) or IsInfinite(A) or (B = 0) then
    Exit(NaN);
  if IsInfinite(B) then
    Exit(A);
  Result := A - B * Trunc(A / B);
end;

function Divide(A, B: Double): Double;
var
  Negative: Boolean;
begin
  if B = 0 then
  begin
    if IsNan(A) or (A = 0) then
      Exit(NaN);
    { The sign of the zero counts. }
    Negative := (A < 0) <> ((PQWord(@B)^ shr 63) = 1);
    if Negative then
      Exit(NegInfinity);
    Exit(Infinity);
  end;
  Result := A / B;
end;

function TXPathBinaryExpr.Evaluate(constref Context: TXPathContext): TXPathValue;
var
  A, B: TXPathValue;
  Nodes: TXPathNodes;
  Index: Integer;
begin
  case Operation of
    OperatorOr:
      Exit(BooleanValue(XPathToBoolean(Left.Evaluate(Context)) or XPathToBoolean(Right.Evaluate(Context))));
    OperatorAnd:
      Exit(BooleanValue(XPathToBoolean(Left.Evaluate(Context)) and XPathToBoolean(Right.Evaluate(Context))));
  end;
  A := Left.Evaluate(Context);
  B := Right.Evaluate(Context);
  case Operation of
    OperatorEqual..OperatorGreaterOrEqual:
      Result := BooleanValue(Compare(Operation, A, B));
    OperatorAdd: Result := NumberValue(XPathToNumber(A) + XPathToNumber(B));
    OperatorSubtract: Result := NumberValue(XPathToNumber(A) - XPathToNumber(B));
    OperatorMultiply: Result := NumberValue(XPathToNumber(A) * XPathToNumber(B));
    OperatorDivide: Result := NumberValue(Divide(XPathToNumber(A), XPathToNumber(B)));
    OperatorModulo: Result := NumberValue(Modulo(XPathToNumber(A), XPathToNumber(B)));
  else
    begin
      if (A.Kind <> XPathNodeSet) or (B.Kind <> XPathNodeSet) then
        raise EXPathError.Create('XPath: "|" needs two node-sets');
      Nodes := A.Nodes;
      SetLength(Nodes, Length(A.Nodes) + Length(B.Nodes));
      for Index := 0 to High(B.Nodes) do
        Nodes[Length(A.Nodes) + Index] := B.Nodes[Index];
      SortNodes(Nodes);
      Result := NodeSetValue(Nodes);
    end;
  end;
end;

constructor TXPathNegateExpr.Create(AOperand: TXPathExpr);
begin
  inherited Create;
  Operand := AOperand;
end;

destructor TXPathNegateExpr.Destroy;
begin
  Operand.Free;
  inherited Destroy;
end;

function TXPathNegateExpr.Evaluate(constref Context: TXPathContext): TXPathValue;
begin
  Result := NumberValue(-XPathToNumber(Operand.Evaluate(Context)));
end;

constructor TXPathLiteralExpr.CreateString(const Text: string);
begin
  inherited Create;
  Value := StringValue(Text);
end;

constructor TXPathLiteralExpr.CreateNumber(Number: Double);
begin
  inherited Create;
  Value := NumberValue(Number);
end;

function TXPathLiteralExpr.Evaluate(constref Context: TXPathContext): TXPathValue;
begin
  Result := Value;
end;

end.
