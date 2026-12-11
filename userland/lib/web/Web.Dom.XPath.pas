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
  XPath 1.0 (W3C Recommendation, 16 November 1999) over libweb's DOM, for
  document.evaluate and the content blocker's ":xpath()" filters.

  The whole language but the namespace axis and variables: location
  paths with the other twelve axes, name tests ("*", "prefix:*", names;
  HTML elements match their name in any case, as browsers do in HTML
  documents), node type tests, predicates (a number means a position),
  filter expressions, "|", the operators with XPath's conversions
  (node-sets compared node by node), and the core function library, of
  which id() and lang() match nothing. Web.Dom.XPath.Values holds the
  data model, Web.Dom.XPath.Parser the grammar, Web.Dom.XPath.Steps
  and Web.Dom.XPath.Functions the evaluation.

  Compile parses an expression once (EXPathError for a bad one); the
  tree is evaluated against any context node.
}
unit Web.Dom.XPath;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom,
  Web.Dom.XPath.Values;

type
  TXPathExpression = class
  private
    FRoot: TXPathExpr;
  public
    destructor Destroy; override;
    { Raises EXPathError for an expression that is not XPath 1.0. }
    class function Compile(const Text: string): TXPathExpression;
    function Evaluate(Context: TNode): TXPathValue;
  end;

{ The value of Expression from Context (EXPathError when it is bad). }
function EvaluateXPath(const Expression: string; Context: TNode): TXPathValue;
{ The nodes (not attributes) a node-set expression picks, in document
  order; nil for a bad expression or another type of value. }
function XPathNodes(const Expression: string; Context: TNode): TNodeArray;

implementation

uses
  Math,
  Web.Dom.XPath.Parser;

destructor TXPathExpression.Destroy;
begin
  FRoot.Free;
  inherited Destroy;
end;

class function TXPathExpression.Compile(const Text: string): TXPathExpression;
begin
  Result := TXPathExpression.Create;
  try
    Result.FRoot := ParseXPath(Text);
  except
    Result.Free;
    raise;
  end;
end;

function TXPathExpression.Evaluate(Context: TNode): TXPathValue;
var
  Start: TXPathContext;
  Mask: TFPUExceptionMask;
begin
  Start.Node := XPathNodeOf(Context);
  Start.Position := 1;
  Start.Size := 1;
  { NaN and the infinities are values in XPath. }
  Mask := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  try
    Result := FRoot.Evaluate(Start);
  finally
    SetExceptionMask(Mask);
  end;
end;

function EvaluateXPath(const Expression: string; Context: TNode): TXPathValue;
var
  Compiled: TXPathExpression;
begin
  Compiled := TXPathExpression.Compile(Expression);
  try
    Result := Compiled.Evaluate(Context);
  finally
    Compiled.Free;
  end;
end;

function XPathNodes(const Expression: string; Context: TNode): TNodeArray;
var
  Value: TXPathValue;
  Index, Count: Integer;
begin
  Result := nil;
  try
    Value := EvaluateXPath(Expression, Context);
  except
    on EXPathError do
      Exit;
  end;
  if Value.Kind <> XPathNodeSet then
    Exit;
  SetLength(Result, Length(Value.Nodes));
  Count := 0;
  for Index := 0 to High(Value.Nodes) do
    if Value.Nodes[Index].Attribute < 0 then
    begin
      Result[Count] := Value.Nodes[Index].Node;
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

end.
