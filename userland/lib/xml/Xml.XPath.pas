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
  XPath 1.0 over the DOM, for programs:

    TXPathExpression  an expression compiled once, evaluated many times
    TXPathEvaluator   an environment (namespace prefixes, variables,
                      extra functions) with the usual questions:
                      Evaluate, SelectNodes, SelectSingleNode,
                      EvaluateString, EvaluateNumber, EvaluateBoolean

  Results are XPath values (Xml.XPath.Values): node-sets in document
  order, strings, numbers or booleans. Prefixes in expressions are the
  evaluator's (RegisterNamespace), not the document's; "xml" is always
  bound. Floating point exceptions are masked while an expression is
  evaluated, so division by zero gives the infinities XPath expects.
  Namespace nodes an expression selects belong to the evaluator and
  live as long as it does.
}
unit Xml.XPath;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Math,
  Xml.Errors,
  Xml.Dom,
  Xml.XPath.Values,
  Xml.XPath.Context,
  Xml.XPath.Syntax,
  Xml.XPath.Parser;

type
  TXPathExpression = class
  private
    FText: string;
    FTree: TXPathNode;
  public
    { Raises EXPathError when Text is not an XPath expression. }
    constructor Create(const Text: string);
    destructor Destroy; override;
    function Evaluate(ContextNode: TXmlNode; Environment: TXPathEnvironment): TXPathValue;
    property Text: string read FText;
  end;

  TXPathEvaluator = class(TXPathEnvironment)
  public
    function Evaluate(const Expression: string; ContextNode: TXmlNode): TXPathValue;
    { The nodes the expression selects; raises unless it is a node-set. }
    function SelectNodes(const Expression: string; ContextNode: TXmlNode): TXmlNodeArray;
    { The first of them, nil when there is none. }
    function SelectSingleNode(const Expression: string; ContextNode: TXmlNode): TXmlNode;
    function EvaluateString(const Expression: string; ContextNode: TXmlNode): string;
    function EvaluateNumber(const Expression: string; ContextNode: TXmlNode): Double;
    function EvaluateBoolean(const Expression: string; ContextNode: TXmlNode): Boolean;
  end;

{ Evaluates Expression at ContextNode with an evaluator of its own (no
  prefixes but xml, no variables). Node-sets with namespace nodes need
  an evaluator that outlives them. }
function EvaluateXPath(const Expression: string; ContextNode: TXmlNode): TXPathValue;

implementation

constructor TXPathExpression.Create(const Text: string);
begin
  inherited Create;
  FText := Text;
  FTree := ParseXPath(Text);
end;

destructor TXPathExpression.Destroy;
begin
  FTree.Free;
  inherited Destroy;
end;

function TXPathExpression.Evaluate(ContextNode: TXmlNode; Environment: TXPathEnvironment): TXPathValue;
var
  SavedMask: TFPUExceptionMask;
begin
  if ContextNode = nil then
    raise EXPathError.CreateXPath('an XPath expression needs a context node');
  SavedMask := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  try
    Result := FTree.Evaluate(MakeContext(ContextNode, 1, 1, Environment));
  finally
    SetExceptionMask(SavedMask);
  end;
end;

function TXPathEvaluator.Evaluate(const Expression: string; ContextNode: TXmlNode): TXPathValue;
var
  Compiled: TXPathExpression;
begin
  Compiled := TXPathExpression.Create(Expression);
  try
    Result := Compiled.Evaluate(ContextNode, Self);
  finally
    Compiled.Free;
  end;
end;

function TXPathEvaluator.SelectNodes(const Expression: string; ContextNode: TXmlNode): TXmlNodeArray;
var
  Value: TXPathValue;
begin
  Value := Evaluate(Expression, ContextNode);
  if Value.Kind <> xvNodeSet then
    raise EXPathError.CreateXPath('"' + Expression + '" does not select nodes');
  Result := Value.Nodes;
end;

function TXPathEvaluator.SelectSingleNode(const Expression: string; ContextNode: TXmlNode): TXmlNode;
var
  Nodes: TXmlNodeArray;
begin
  Nodes := SelectNodes(Expression, ContextNode);
  if Nodes = nil then
    Result := nil
  else
    Result := Nodes[0];
end;

function TXPathEvaluator.EvaluateString(const Expression: string; ContextNode: TXmlNode): string;
begin
  Result := XPathToString(Evaluate(Expression, ContextNode));
end;

function TXPathEvaluator.EvaluateNumber(const Expression: string; ContextNode: TXmlNode): Double;
begin
  Result := XPathToNumber(Evaluate(Expression, ContextNode));
end;

function TXPathEvaluator.EvaluateBoolean(const Expression: string; ContextNode: TXmlNode): Boolean;
begin
  Result := XPathToBoolean(Evaluate(Expression, ContextNode));
end;

function EvaluateXPath(const Expression: string; ContextNode: TXmlNode): TXPathValue;
var
  Evaluator: TXPathEvaluator;
begin
  Evaluator := TXPathEvaluator.Create;
  try
    Result := Evaluator.Evaluate(Expression, ContextNode);
  finally
    Evaluator.Free;
  end;
end;

end.
