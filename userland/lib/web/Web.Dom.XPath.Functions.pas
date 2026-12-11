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
  XPath 1.0's core function library (section 4): node-set functions
  (last, position, count, local-name, namespace-uri, name; id gives
  nothing), string functions (string, concat, starts-with, contains,
  substring-before, substring-after, substring, string-length,
  normalize-space, translate), boolean functions (boolean, not, true,
  false; lang is false) and number functions (number, sum, floor,
  ceiling, round). Strings count characters (UTF-8 is decoded where it
  matters: substring, string-length, translate). The parser checks the
  name and the number of arguments.
}
unit Web.Dom.XPath.Functions;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom.XPath.Values;

type
  TXPathFunction = (FunctionLast, FunctionPosition, FunctionCount, FunctionId, FunctionLocalName,
    FunctionNamespaceUri, FunctionName, FunctionString, FunctionConcat, FunctionStartsWith, FunctionContains,
    FunctionSubstringBefore, FunctionSubstringAfter, FunctionSubstring, FunctionStringLength,
    FunctionNormalizeSpace, FunctionTranslate, FunctionBoolean, FunctionNot, FunctionTrue, FunctionFalse,
    FunctionLang, FunctionNumber, FunctionSum, FunctionFloor, FunctionCeiling, FunctionRound);

  TXPathFunctionCall = class(TXPathExpr)
  public
    Callee: TXPathFunction;
    Arguments: array of TXPathExpr;
    destructor Destroy; override;
    function Evaluate(constref Context: TXPathContext): TXPathValue; override;
  end;

{ The function of Name and whether Count arguments suit it. }
function FindXPathFunction(const Name: string; out Callee: TXPathFunction): Boolean;
function XPathArgumentsFit(Callee: TXPathFunction; Count: Integer): Boolean;

implementation

uses
  Math,
  Web.Atoms,
  Web.Dom;

const
  FunctionNames: array[TXPathFunction] of string = ('last', 'position', 'count', 'id', 'local-name',
    'namespace-uri', 'name', 'string', 'concat', 'starts-with', 'contains', 'substring-before', 'substring-after',
    'substring', 'string-length', 'normalize-space', 'translate', 'boolean', 'not', 'true', 'false', 'lang',
    'number', 'sum', 'floor', 'ceiling', 'round');
  { The fewest and most arguments (-1: any number). }
  FunctionArity: array[TXPathFunction] of array[0..1] of Integer = ((0, 0), (0, 0), (1, 1), (1, 1), (0, 1),
    (0, 1), (0, 1), (0, 1), (2, -1), (2, 2), (2, 2), (2, 2), (2, 2), (2, 3), (0, 1), (0, 1), (3, 3), (1, 1),
    (1, 1), (0, 0), (0, 0), (1, 1), (0, 1), (1, 1), (1, 1), (1, 1), (1, 1));

function FindXPathFunction(const Name: string; out Callee: TXPathFunction): Boolean;
var
  Item: TXPathFunction;
begin
  for Item := Low(TXPathFunction) to High(TXPathFunction) do
    if FunctionNames[Item] = Name then
    begin
      Callee := Item;
      Exit(True);
    end;
  Callee := FunctionLast;
  Result := False;
end;

function XPathArgumentsFit(Callee: TXPathFunction; Count: Integer): Boolean;
begin
  Result := (Count >= FunctionArity[Callee][0]) and
    ((FunctionArity[Callee][1] < 0) or (Count <= FunctionArity[Callee][1]));
end;

destructor TXPathFunctionCall.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(Arguments) do
    Arguments[Index].Free;
  inherited Destroy;
end;

{ UTF-8 text as code points and back. }
function CodePoints(const Text: string): UnicodeString;
begin
  Result := UTF8Decode(Text);
end;

function FromCodePoints(const Text: UnicodeString): string;
begin
  Result := UTF8Encode(Text);
end;

function NormalizeSpace(const Text: string): string;
var
  Index: Integer;
  Space: Boolean;
begin
  Result := '';
  Space := False;
  for Index := 1 to Length(Text) do
    if Text[Index] in [' ', #9, #10, #13] then
      Space := Result <> ''
    else
    begin
      if Space then
        Result := Result + ' ';
      Space := False;
      Result := Result + Text[Index];
    end;
end;

{ Floor and ceiling of any double (Math's give integers). }
function FloorValue(Number: Double): Double;
begin
  if IsNan(Number) or IsInfinite(Number) then
    Exit(Number);
  Result := Int(Number);
  if Result > Number then
    Result := Result - 1;
end;

function CeilingValue(Number: Double): Double;
begin
  if IsNan(Number) or IsInfinite(Number) then
    Exit(Number);
  Result := Int(Number);
  if Result < Number then
    Result := Result + 1;
end;

function XPathRound(Number: Double): Double;
begin
  if IsNan(Number) or IsInfinite(Number) or (Number = 0) then
    Exit(Number);
  { Halves go up; a negative number rounding to zero stays negative zero. }
  Result := FloorValue(Number + 0.5);
  if (Result = 0) and (Number < 0) then
    Result := -0.0;
end;

function Substring(const Text: string; Start: Double; HasLength: Boolean; Count: Double): string;
var
  Chars: UnicodeString;
  First, Last: Double;
  Index: Integer;
begin
  Chars := CodePoints(Text);
  First := XPathRound(Start);
  if HasLength then
    Last := First + XPathRound(Count)
  else
    Last := Infinity;
  Result := '';
  if IsNan(First) or IsNan(Last) then
    Exit;
  { Characters at positions p with First <= p < Last. }
  for Index := 1 to Length(Chars) do
    if (Index >= First) and (Index < Last) then
      Result := Result + FromCodePoints(Chars[Index]);
end;

function Translate(const Text, Source, Target: string): string;
var
  Chars, From, Into, Output: UnicodeString;
  Index, Found: Integer;
begin
  Chars := CodePoints(Text);
  From := CodePoints(Source);
  Into := CodePoints(Target);
  Output := '';
  for Index := 1 to Length(Chars) do
  begin
    Found := Pos(Chars[Index], From);
    if Found = 0 then
      Output := Output + Chars[Index]
    else if Found <= Length(Into) then
      Output := Output + Into[Found];
  end;
  Result := FromCodePoints(Output);
end;

function NodeName(constref Node: TXPathNode; Qualified: Boolean): string;
var
  Owner: TNode;
begin
  Owner := Node.Node;
  if Owner = nil then
    Exit('');
  if Node.Attribute >= 0 then
    Exit(NameOfAtom(TElement(Owner).AttributeAt(Node.Attribute)^.LocalName));
  case Owner.NodeType of
    NodeTypeElement:
      if Qualified then
      begin
        Result := TElement(Owner).LocalName;
        if TElement(Owner).Prefix <> '' then
          Result := TElement(Owner).Prefix + ':' + Result;
      end
      else
        Result := TElement(Owner).LocalName;
    NodeTypeProcessingInstruction: Result := TProcessingInstruction(Owner).Target;
  else
    Result := '';
  end;
end;

function TXPathFunctionCall.Evaluate(constref Context: TXPathContext): TXPathValue;

  function Argument(Index: Integer): TXPathValue;
  begin
    Result := Arguments[Index].Evaluate(Context);
  end;

  function TextArgument(Index: Integer): string;
  begin
    if Index > High(Arguments) then
      Result := XPathNodeString(Context.Node)
    else
      Result := XPathToString(Argument(Index));
  end;

  { The first node of the argument, or the context node without one. }
  function NodeArgument(out Node: TXPathNode): Boolean;
  var
    Value: TXPathValue;
  begin
    if Length(Arguments) = 0 then
    begin
      Node := Context.Node;
      Exit(True);
    end;
    Value := Argument(0);
    if Value.Kind <> XPathNodeSet then
      raise EXPathError.Create('XPath: ' + FunctionNames[Callee] + '() needs a node-set');
    Result := Length(Value.Nodes) > 0;
    if Result then
      Node := Value.Nodes[0];
  end;

var
  Value: TXPathValue;
  Node: TXPathNode;
  Text, Other: string;
  Index, Found: Integer;
  Total: Double;
begin
  case Callee of
    FunctionLast: Result := NumberValue(Context.Size);
    FunctionPosition: Result := NumberValue(Context.Position);
    FunctionCount, FunctionSum:
      begin
        Value := Argument(0);
        if Value.Kind <> XPathNodeSet then
          raise EXPathError.Create('XPath: ' + FunctionNames[Callee] + '() needs a node-set');
        if Callee = FunctionCount then
          Result := NumberValue(Length(Value.Nodes))
        else
        begin
          Total := 0;
          for Index := 0 to High(Value.Nodes) do
            Total := Total + XPathStringToNumber(XPathNodeString(Value.Nodes[Index]));
          Result := NumberValue(Total);
        end;
      end;
    FunctionId: Result := NodeSetValue(nil);
    FunctionLocalName, FunctionName:
      if NodeArgument(Node) then
        Result := StringValue(NodeName(Node, Callee = FunctionName))
      else
        Result := StringValue('');
    FunctionNamespaceUri:
      if NodeArgument(Node) and (Node.Attribute < 0) and (Node.Node.NodeType = NodeTypeElement) then
        Result := StringValue(TElement(Node.Node).NamespaceUri)
      else
        Result := StringValue('');
    FunctionString: Result := StringValue(TextArgument(0));
    FunctionConcat:
      begin
        Text := '';
        for Index := 0 to High(Arguments) do
          Text := Text + XPathToString(Argument(Index));
        Result := StringValue(Text);
      end;
    FunctionStartsWith:
      begin
        Text := TextArgument(0);
        Other := TextArgument(1);
        Result := BooleanValue(Copy(Text, 1, Length(Other)) = Other);
      end;
    FunctionContains: Result := BooleanValue(Pos(TextArgument(1), TextArgument(0)) > 0);
    FunctionSubstringBefore, FunctionSubstringAfter:
      begin
        Text := TextArgument(0);
        Other := TextArgument(1);
        Found := Pos(Other, Text);
        if Found = 0 then
          Result := StringValue('')
        else if Callee = FunctionSubstringBefore then
          Result := StringValue(Copy(Text, 1, Found - 1))
        else
          Result := StringValue(Copy(Text, Found + Length(Other), MaxInt));
      end;
    FunctionSubstring:
      if Length(Arguments) = 3 then
        Result := StringValue(Substring(TextArgument(0), XPathToNumber(Argument(1)), True,
          XPathToNumber(Argument(2))))
      else
        Result := StringValue(Substring(TextArgument(0), XPathToNumber(Argument(1)), False, 0));
    FunctionStringLength: Result := NumberValue(Length(CodePoints(TextArgument(0))));
    FunctionNormalizeSpace: Result := StringValue(NormalizeSpace(TextArgument(0)));
    FunctionTranslate: Result := StringValue(Translate(TextArgument(0), TextArgument(1), TextArgument(2)));
    FunctionBoolean: Result := BooleanValue(XPathToBoolean(Argument(0)));
    FunctionNot: Result := BooleanValue(not XPathToBoolean(Argument(0)));
    FunctionTrue: Result := BooleanValue(True);
    FunctionFalse, FunctionLang: Result := BooleanValue(False);
    FunctionNumber:
      if Length(Arguments) = 0 then
        Result := NumberValue(XPathStringToNumber(XPathNodeString(Context.Node)))
      else
        Result := NumberValue(XPathToNumber(Argument(0)));
    FunctionFloor: Result := NumberValue(FloorValue(XPathToNumber(Argument(0))));
    FunctionCeiling: Result := NumberValue(CeilingValue(XPathToNumber(Argument(0))));
  else
    Result := NumberValue(XPathRound(XPathToNumber(Argument(0))));
  end;
end;

end.
